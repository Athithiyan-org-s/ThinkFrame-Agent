begin;
-- User-initiated encrypted .tfc copies only. No model, title, transcript,
-- key material or authority to resume execution enters the archive index.
create table private.chat_copies(
  workspace_id uuid not null,
  actor_id uuid not null,
  id uuid not null,
  created_at timestamptz not null default clock_timestamp(),
  ciphertext bytea not null check(octet_length(ciphertext) between 80 and 1048576),
  primary key(workspace_id,actor_id,id),
  foreign key(workspace_id,actor_id) references public.workspace_members(workspace_id,user_id) on delete cascade
);
alter table private.chat_copies enable row level security;
alter table private.chat_copies force row level security;
revoke all on private.chat_copies from public,anon,authenticated,service_role;

create function public.personal_chat_copies(p_workspace uuid,p_actor uuid,p_action text,
    p_id uuid default null,p_ciphertext text default null,p_confirm boolean default false)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); data bytea; enabled boolean; items jsonb;
begin
  if actor is null or p_actor is distinct from actor or p_workspace is null
     or p_action is null or p_action not in ('list','save','read','delete')
     or (p_action='list')<>(p_id is null) or (p_action='save')<>(p_ciphertext is not null)
     or p_confirm is distinct from (p_action in ('save','delete'))
     or not private.admin_account_active(actor) then
    raise exception 'Invalid copy request' using errcode='42501';
  end if;
  perform 1 from public.workspace_members where workspace_id=p_workspace and user_id=actor and status='active'
    for share;
  if not found then raise exception 'Membership required' using errcode='42501'; end if;
  enabled:=private.job_actor_allowed(p_workspace,actor)
    and private.workload_admitted(actor,p_workspace,'chat_copies_enabled')
    and exists(select from private.admin_feature_configs f where f.config_key='chat_copies_enabled'
      and f.role_key='all' and f.client_type='all' and f.enabled
      and ((f.scope_type='global' and f.scope_id='global') or
           (f.scope_type='workspace' and f.scope_id=p_workspace::text)));
  if p_action in ('save','delete') then
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,31));
  end if;
  if p_action='save' then
    if enabled is not true or octet_length(p_ciphertext)>1398104 then
      raise exception 'Save unavailable' using errcode='42501';
    end if;
    data:=decode(p_ciphertext,'base64');
    if octet_length(data) not between 80 and 1048576
      or position(convert_to(E'ThinkFrame private conversation v1\n','UTF8') in data)<>1 then
      raise exception 'Invalid archive' using errcode='22023';
    end if;
    if exists(select from private.chat_copies where workspace_id=p_workspace and actor_id=actor and id=p_id) then
      if not exists(select from private.chat_copies where workspace_id=p_workspace and actor_id=actor
        and id=p_id and ciphertext=data) then raise exception 'Copy changed' using errcode='23505'; end if;
    else
      if (select count(*) from private.chat_copies where workspace_id=p_workspace and actor_id=actor)>=20 then
        raise exception 'Copy quota reached' using errcode='23505';
      end if;
      insert into private.chat_copies(workspace_id,actor_id,id,ciphertext) values(p_workspace,actor,p_id,data);
    end if;
    data:=null;
  elsif p_action='read' then
    select ciphertext into data from private.chat_copies
      where workspace_id=p_workspace and actor_id=actor and id=p_id;
    if not found then raise exception 'Copy unavailable' using errcode='42501'; end if;
  elsif p_action='delete' then
    delete from private.chat_copies where workspace_id=p_workspace and actor_id=actor and id=p_id;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',id,'created_at',created_at,
    'bytes',octet_length(ciphertext)) order by created_at desc,id),'[]'::jsonb) into items
    from private.chat_copies where workspace_id=p_workspace and actor_id=actor;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'action',p_action,
    'id',p_id,'enabled',enabled,'copies',items,'ciphertext',replace(encode(data,'base64'),E'\n',''));
end
$$;
revoke all on function public.personal_chat_copies(uuid,uuid,text,uuid,text,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.personal_chat_copies(uuid,uuid,text,uuid,text,boolean) to authenticated;
notify pgrst,'reload schema';
commit;
