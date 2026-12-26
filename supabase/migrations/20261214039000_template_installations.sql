-- Incremental marketplace state over the private version library. Retain
-- installation metadata after withdrawal without copying publisher grants.
begin;
create table private.template_installs (
  workspace_id uuid not null references public.workspaces on delete cascade,
  actor_id uuid not null references auth.users on delete cascade,
  copy_id uuid not null,
  kind text not null check(kind in ('agent','workflow')),
  publisher uuid not null,
  source_id uuid not null,
  source_revision integer not null,
  copy_revision integer not null,
  fingerprint text not null,
  primary key(workspace_id,actor_id,copy_id),
  unique(workspace_id,actor_id,kind,publisher,source_id)
);
create table private.template_events (
  id uuid primary key, workspace_id uuid not null references public.workspaces on delete cascade,
  actor_id uuid not null references auth.users on delete cascade,
  kind text not null, copy_id uuid not null, source_id uuid not null, source_revision integer not null,
  action text not null, command_digest bytea not null, created_at timestamptz not null default clock_timestamp()
);
create index template_event_history on private.template_events(workspace_id,actor_id,kind,created_at desc);
alter table private.template_installs enable row level security;
alter table private.template_installs force row level security;
alter table private.template_events enable row level security;
alter table private.template_events force row level security;
revoke all on private.template_installs,private.template_events from public,anon,authenticated,service_role;

create function private.template_hash(v private.workspace_library_versions) returns text
language sql immutable set search_path='' as $$
  select encode(sha256(convert_to(jsonb_build_array(v.kind,v.title,v.project,v.content)::text,'UTF8')),'hex')
$$;
create function public.template_manager(p_workspace uuid,p_kind text,p_action text,p_query text,p_offset integer,p_change jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); src private.workspace_library_versions%rowtype;
  local_version private.workspace_library_versions%rowtype; installed private.template_installs%rowtype;
  command_id uuid; copy uuid; publisher_id uuid; source uuid; op text; fingerprint text;
  expected integer; stamp bytea; page jsonb; history jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  if p_kind is null or p_kind not in ('workflow','agent') or p_action is null
    or p_action not in ('catalog','installed') or p_query is null or length(p_query)>80
    or p_offset is null or p_offset not between 0 and 30000 then
    raise exception 'Invalid search' using errcode='22023'; end if;
  if p_change is not null then
    if jsonb_typeof(p_change) is distinct from 'object' or p_change->'consent' is distinct from 'true'::jsonb
       or octet_length(p_change::text)>1024 then raise exception 'Consent required' using errcode='42501'; end if;
    command_id:=(p_change->>'id')::uuid; copy:=(p_change->>'copy_id')::uuid;
    publisher_id:=(p_change->>'publisher')::uuid; source:=(p_change->>'source_id')::uuid;
    expected:=(p_change->>'source_revision')::integer; op:=p_change->>'operation';
    fingerprint:=p_change->>'fingerprint';
    stamp:=sha256(convert_to(p_change::text,'UTF8'));
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,23));
    if exists(select from private.template_events where id=command_id) then
      if not exists(select from private.template_events where id=command_id and actor_id=actor
        and workspace_id=p_workspace and kind=p_kind and command_digest=stamp) then
        raise exception 'Command conflict' using errcode='23505'; end if;
      return public.template_manager(p_workspace,p_kind,p_action,p_query,p_offset,null);
    end if;
    select * into installed from private.template_installs where workspace_id=p_workspace and actor_id=actor and copy_id=copy;
    select * into local_version from private.workspace_library_versions
      where workspace_id=p_workspace and actor_id=actor and id=copy order by revision desc limit 1 for update;
    if op='install' then
      if installed.copy_id is not null or local_version.id is not null or
         (select count(*) from private.template_installs where workspace_id=p_workspace and actor_id=actor)>=300 then
        raise exception 'Copy already exists or capacity reached' using errcode='23505'; end if;
    elsif op in ('upgrade','uninstall','detach') then
      if (installed.kind,installed.publisher,installed.source_id,installed.copy_revision)
        is distinct from (p_kind,publisher_id,source,(p_change->>'copy_revision')::integer) then
        raise exception 'Installation changed' using errcode='23505'; end if;
      if op<>'detach' and (local_version.revision is distinct from installed.copy_revision
        or private.template_hash(local_version) is distinct from installed.fingerprint
        or exists(select from private.workspace_library_versions where workspace_id=p_workspace
          and actor_id=actor and id=copy and published)) then
        raise exception 'Preserve local changes' using errcode='23505'; end if;
    else raise exception 'Unsupported operation' using errcode='22023'; end if;
    if op in ('install','upgrade') then
      select v.* into src from private.workspace_library_versions v join public.workspace_members m
        on m.workspace_id=v.workspace_id and m.user_id=v.actor_id and m.role in ('owner','admin') and m.status='active'
        where v.workspace_id=p_workspace and v.actor_id=publisher_id and v.id=source and v.revision=expected
          and v.kind=p_kind and v.published for share of v,m;
      if not found or private.template_hash(src) is distinct from fingerprint
        or (op='upgrade' and expected<=installed.source_revision) then
        raise exception 'Publication changed' using errcode='23505'; end if;
      perform private.workspace_library_impl(p_workspace,jsonb_build_object('operation','save','kind',p_kind,
        'id',copy,'revision',coalesce(installed.copy_revision,0),'title',src.title,'project',src.project,'content',src.content));
      insert into private.template_installs values(p_workspace,actor,copy,p_kind,publisher_id,source,
        expected,coalesce(installed.copy_revision,0)+1,fingerprint)
        on conflict(workspace_id,actor_id,copy_id) do update set source_revision=excluded.source_revision,
          copy_revision=excluded.copy_revision,fingerprint=excluded.fingerprint;
    else
      if (installed.source_revision,installed.fingerprint) is distinct from (expected,fingerprint) then
        raise exception 'Installation changed' using errcode='23505'; end if;
      if op='uninstall' then
        perform private.workspace_library_impl(p_workspace,jsonb_build_object('operation','delete',
          'kind',p_kind,'id',copy,'revision',installed.copy_revision));
      end if;
      delete from private.template_installs where workspace_id=p_workspace and actor_id=actor and copy_id=copy;
    end if;
    insert into private.template_events(id,workspace_id,actor_id,kind,copy_id,source_id,source_revision,action,command_digest)
      values(command_id,p_workspace,actor,p_kind,copy,source,expected,op,stamp);
  end if;

  with published as (
    select v.*,private.template_hash(v) as source_digest from private.workspace_library_versions v join public.workspace_members m
      on m.workspace_id=v.workspace_id and m.user_id=v.actor_id and m.status='active' and m.role in ('owner','admin')
      where v.workspace_id=p_workspace and v.kind=p_kind and v.published
  ), owned as (
    select * from private.template_installs where workspace_id=p_workspace and actor_id=actor and kind=p_kind
  ), matches as (
    select case when v.id is not null then to_jsonb(v)-'source_digest' end as publication,v.source_digest as digest,
      to_jsonb(i)-'actor_id'-'workspace_id' as installation,
      case when i.copy_id is not null then not exists(
        select from private.workspace_library_versions l where l.workspace_id=p_workspace and l.actor_id=actor
        and l.id=i.copy_id and l.revision=i.copy_revision and private.template_hash(l)=i.fingerprint)
        or exists(select from private.workspace_library_versions l where l.workspace_id=p_workspace
        and l.actor_id=actor and l.id=i.copy_id and (l.revision>i.copy_revision or l.published)) end as changed
    from published v full join owned i on v.actor_id=i.publisher and v.id=i.source_id
    where ((p_action='catalog' and v.id is not null) or (p_action='installed' and i.copy_id is not null))
      and (p_query='' or strpos(lower(coalesce(v.title,'')||' '||coalesce(v.project,'')||' '||
        coalesce(i.copy_id::text,'')),lower(p_query))>0)
    order by v.created_at desc nulls last,v.actor_id,v.id,i.copy_id limit 10 offset p_offset
  ) select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into page from matches x;
  select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) into history from (
    select id,action,copy_id,source_id,source_revision,created_at from private.template_events
    where workspace_id=p_workspace and actor_id=actor and kind=p_kind order by created_at desc limit 50) t;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'kind',p_kind,'entries',page,'history',history);
end $$;
revoke all on function private.template_hash(private.workspace_library_versions),
 public.template_manager(uuid,text,text,text,integer,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.template_manager(uuid,text,text,text,integer,jsonb) to authenticated;
commit;
