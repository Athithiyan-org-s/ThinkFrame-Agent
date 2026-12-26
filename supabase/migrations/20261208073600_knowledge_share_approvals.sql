begin;

-- The action is deliberately narrow: promote an existing private document
-- to workspace visibility. The request cannot grant arbitrary SQL or tools.
create table private.knowledge_share_approvals (
  id uuid primary key,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  requester_id uuid not null references auth.users(id) on delete cascade,
  document_id uuid not null,
  title text not null check (length(title) between 1 and 160),
  revision text not null check (revision ~ '^[0-9a-f]{64}$'),
  content_digest text not null check (content_digest ~ '^[0-9a-f]{64}$'),
  state text not null default 'pending' check(state in ('pending','approved','rejected','revoked','executed')),
  reviewer_id uuid,
  created_at timestamptz not null default clock_timestamp(),
  expires_at timestamptz not null,
  decided_at timestamptz,
  executed_at timestamptz,
  check (reviewer_id is null or reviewer_id<>requester_id),
  check (expires_at>created_at and expires_at<=created_at+interval '24 hours'),
  check ((state='executed')=(executed_at is not null)),
  check (state not in ('approved','rejected','executed') or (reviewer_id is not null and decided_at is not null))
);
create index knowledge_share_scope_idx on private.knowledge_share_approvals(workspace_id,created_at desc,id);
create index knowledge_share_requester_idx on private.knowledge_share_approvals(workspace_id,requester_id,created_at desc);
alter table private.knowledge_share_approvals enable row level security;
alter table private.knowledge_share_approvals force row level security;
revoke all on private.knowledge_share_approvals from public,anon,authenticated,service_role;

create function private.share_reviewer_allowed(p_workspace uuid,p_user uuid)
returns boolean language sql stable security invoker set search_path='' as $$
  select private.job_actor_allowed(p_workspace,p_user) and exists(
    select 1 from public.workspace_members where workspace_id=p_workspace and user_id=p_user
      and status='active' and role in ('owner','admin'))
$$;
revoke all on function private.share_reviewer_allowed(uuid,uuid) from public,anon,authenticated,service_role;

-- Include actual ordered text and positions, not just the stored revision.
-- The document row is locked by the caller while this digest is computed.
create function private.knowledge_share_digest(p_document uuid)
returns text language sql stable security invoker set search_path='' as $$
  select case when count(*) between 1 and 512 and sum(octet_length(c.content))<=262144
    then encode(extensions.digest(convert_to(jsonb_agg(
      jsonb_build_array(c.ordinal,c.start_character,c.content) order by c.ordinal)::text,'UTF8'),'sha256'),'hex')
    else null end
  from private.knowledge_chunks c where c.document_id=p_document
$$;
revoke all on function private.knowledge_share_digest(uuid) from public,anon,authenticated,service_role;

create function private.knowledge_share_projection(a private.knowledge_share_approvals)
returns jsonb language sql stable security invoker set search_path='' as $$
  select jsonb_build_object('id',(a).id,'workspace_id',(a).workspace_id,'requester_id',(a).requester_id,
    'document_id',(a).document_id,'title',(a).title,'revision',(a).revision,'content_digest',(a).content_digest,
    'action','share_document','state',case when (a).state in ('pending','approved') and (a).expires_at<=now()
      then 'expired' else (a).state end,
    'reviewer_id',(a).reviewer_id,'created_at',(a).created_at,'expires_at',(a).expires_at,
    'decided_at',(a).decided_at,'executed_at',(a).executed_at)
$$;
revoke all on function private.knowledge_share_projection(private.knowledge_share_approvals)
  from public,anon,authenticated,service_role;

create function private.record_share_event(a private.knowledge_share_approvals,p_actor uuid,p_event text)
returns void language sql security invoker set search_path='' as $$
  insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
    values(p_actor,(a).workspace_id,p_event,jsonb_build_object('approval_id',(a).id,
      'action','share_document','document_id',(a).document_id,'revision',(a).revision,
      'content_digest',(a).content_digest))
$$;
revoke all on function private.record_share_event(private.knowledge_share_approvals,uuid,text)
  from public,anon,authenticated,service_role;

create function private.request_knowledge_share_impl(p_id uuid,p_workspace uuid,p_document uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); a private.knowledge_share_approvals%rowtype;
  d private.knowledge_documents%rowtype; digest text; stamp timestamptz:=clock_timestamp();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or not exists(select 1 from public.workspaces where id=p_workspace and kind='organization') then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_id is null or p_document is null then raise exception 'Invalid approval' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into a from private.knowledge_share_approvals where id=p_id;
  if found then
    if (a.workspace_id,a.requester_id,a.document_id) is distinct from (p_workspace,actor,p_document) then
      raise exception 'Approval conflict' using errcode='23505';
    end if;
    return private.knowledge_share_projection(a);
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,9));
  if (select count(*) from private.knowledge_share_approvals where workspace_id=p_workspace
    and requester_id=actor and created_at>stamp-interval '24 hours')>=20 then
    raise exception 'Approval capacity reached' using errcode='22023';
  end if;
  select * into d from private.knowledge_documents where id=p_document and workspace_id=p_workspace
    and author_id=actor and visibility='private' and expires_at>stamp for update;
  if not found then raise exception 'Document unavailable' using errcode='42501'; end if;
  digest:=private.knowledge_share_digest(d.id);
  if digest is null then raise exception 'Invalid document snapshot' using errcode='22023'; end if;
  if exists(select 1 from private.knowledge_share_approvals where workspace_id=p_workspace
    and requester_id=actor and document_id=d.id and state in ('pending','approved') and expires_at>stamp) then
    raise exception 'Approval already pending' using errcode='23505';
  end if;
  insert into private.knowledge_share_approvals(id,workspace_id,requester_id,document_id,title,revision,content_digest,created_at,expires_at)
    values(p_id,p_workspace,actor,d.id,d.title,d.revision,digest,stamp,least(d.expires_at,stamp+interval '24 hours'))
    returning * into a;
  perform private.record_share_event(a,actor,'knowledge.share.requested');
  return private.knowledge_share_projection(a);
end $$;

create function private.list_knowledge_shares_impl(p_workspace uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select coalesce(jsonb_agg(data order by created_at desc,id),'[]'::jsonb)
  from (
    select a.id,a.created_at,private.knowledge_share_projection(a) data
    from private.knowledge_share_approvals a
    where a.workspace_id=p_workspace and private.job_actor_allowed(a.workspace_id,auth.uid())
      and (a.requester_id=auth.uid() or private.share_reviewer_allowed(a.workspace_id,auth.uid()))
    order by a.created_at desc,a.id limit 50
  ) bounded
$$;

create function private.change_knowledge_share_impl(p_id uuid,p_workspace uuid,p_digest text,p_action text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); a private.knowledge_share_approvals%rowtype;
  d private.knowledge_documents%rowtype; stamp timestamptz:=clock_timestamp();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_id is null or p_digest is null or p_digest !~ '^[0-9a-f]{64}$'
    or p_action is null or p_action not in ('approve','reject','revoke','execute') then
    raise exception 'Invalid approval action' using errcode='22023';
  end if;
  select * into a from private.knowledge_share_approvals where id=p_id and workspace_id=p_workspace for update;
  if not found or a.content_digest<>p_digest then raise exception 'Approval unavailable' using errcode='42501'; end if;
  if p_action in ('approve','reject') then
    if actor=a.requester_id or not private.share_reviewer_allowed(p_workspace,actor) then
      raise exception 'Independent reviewer required' using errcode='42501';
    end if;
    if a.reviewer_id = actor and (
      (p_action = 'approve' and a.state = 'approved')
      or (p_action = 'reject' and a.state = 'rejected')
    ) then
      return private.knowledge_share_projection(a);
    end if;
    if a.state<>'pending' or a.expires_at<=stamp then raise exception 'Approval changed' using errcode='23505'; end if;
    if not private.job_actor_allowed(p_workspace,a.requester_id) then raise exception 'Requester unavailable' using errcode='42501'; end if;
    update private.knowledge_share_approvals set
      state=case when p_action='approve' then 'approved' else 'rejected' end,
      reviewer_id=actor,decided_at=stamp where id=a.id returning * into a;
  elsif p_action='revoke' then
    if actor<>a.requester_id then raise exception 'Forbidden' using errcode='42501'; end if;
    if a.state='revoked' then return private.knowledge_share_projection(a); end if;
    if a.state not in ('pending','approved') then raise exception 'Approval changed' using errcode='23505'; end if;
    update private.knowledge_share_approvals set state='revoked' where id=a.id returning * into a;
  else
    if actor<>a.requester_id then raise exception 'Forbidden' using errcode='42501'; end if;
    if a.state='executed' then return private.knowledge_share_projection(a); end if;
    if a.state<>'approved' or a.expires_at<=stamp or a.reviewer_id is null
      or not private.share_reviewer_allowed(p_workspace,a.reviewer_id) then
      raise exception 'Approval unavailable' using errcode='42501';
    end if;
    select * into d from private.knowledge_documents where id=a.document_id and workspace_id=p_workspace
      and author_id=actor and visibility='private' and expires_at>stamp for update;
    if not found or (d.title,d.revision) is distinct from (a.title,a.revision)
      or private.knowledge_share_digest(d.id) is distinct from a.content_digest then
      raise exception 'Document changed' using errcode='23505';
    end if;
    -- Exact authorized effect and approval consumption are one transaction.
    update private.knowledge_documents set visibility='workspace' where id=d.id;
    update private.knowledge_share_approvals set state='executed',executed_at=stamp where id=a.id returning * into a;
  end if;
  perform private.record_share_event(a,actor,'knowledge.share.'||a.state);
  return private.knowledge_share_projection(a);
end $$;

revoke all on function private.request_knowledge_share_impl(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.request_knowledge_share_impl(uuid,uuid,uuid) to authenticated;
create function public.request_knowledge_share(p_id uuid,p_workspace uuid,p_document uuid) returns jsonb language sql security invoker set search_path='' as $$
  select private.request_knowledge_share_impl(p_id,p_workspace,p_document)
$$;
revoke all on function public.request_knowledge_share(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.request_knowledge_share(uuid,uuid,uuid) to authenticated;

revoke all on function private.list_knowledge_shares_impl(uuid) from public,anon,authenticated,service_role;
grant execute on function private.list_knowledge_shares_impl(uuid) to authenticated;
create function public.list_knowledge_shares(p_workspace uuid) returns jsonb language sql security invoker set search_path='' as $$
  select private.list_knowledge_shares_impl(p_workspace)
$$;
revoke all on function public.list_knowledge_shares(uuid) from public,anon,authenticated,service_role;
grant execute on function public.list_knowledge_shares(uuid) to authenticated;

revoke all on function private.change_knowledge_share_impl(uuid,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function private.change_knowledge_share_impl(uuid,uuid,text,text) to authenticated;
create function public.change_knowledge_share(p_id uuid,p_workspace uuid,p_digest text,p_action text) returns jsonb language sql security invoker set search_path='' as $$
  select private.change_knowledge_share_impl(p_id,p_workspace,p_digest,p_action)
$$;
revoke all on function public.change_knowledge_share(uuid,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.change_knowledge_share(uuid,uuid,text,text) to authenticated;
commit;
