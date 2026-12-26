begin;
create table private.direct_tool_consents (
    id uuid primary key,
    workspace_id uuid not null references public.workspaces(id) on delete cascade,
    requester_id uuid not null references auth.users(id) on delete cascade,
    tool_name text not null check(tool_name in ('json_keys','media_info')),
    title text not null check(length(title) between 1 and 160),
    content_digest text not null check(content_digest ~ '^[0-9a-f]{64}$'),
    state text not null default 'pending' check(state in ('pending','approved','rejected','revoked','executed')),
    reviewer_id uuid check(reviewer_id<>requester_id),
    created_at timestamptz not null default clock_timestamp(),
    expires_at timestamptz not null default clock_timestamp()+interval '15 minutes',
    decided_at timestamptz,
    claimed_at timestamptz,
    executed_at timestamptz
);
create index direct_tool_consents_scope on private.direct_tool_consents(workspace_id,created_at desc);
alter table private.direct_tool_consents enable row level security;
alter table private.direct_tool_consents force row level security;
revoke all on private.direct_tool_consents from public,anon,authenticated,service_role;

create function private.tool_consent_view(a private.direct_tool_consents)
returns jsonb language sql stable set search_path='' as $$
    select (to_jsonb(a)-'claimed_at') || jsonb_build_object('action','tool_execution',
        'state',case when a.state in ('pending','approved') and a.expires_at<=now()
                     then 'expired' else a.state end)
$$;
revoke all on function private.tool_consent_view(private.direct_tool_consents) from public,anon,authenticated,service_role;

create function public.direct_tool_consent(p_workspace uuid,p_operation text,p_id uuid default null,
    p_digest text default null,p_tool text default null,p_title text default null,p_input text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
    actor uuid := auth.uid();
    a private.direct_tool_consents%rowtype;
    reviewer boolean := private.share_reviewer_allowed(p_workspace,actor);
    result jsonb;
begin
    if actor is null or private.job_actor_allowed(p_workspace,actor) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    if p_operation='list_tools' then
        select coalesce(jsonb_agg(private.tool_consent_view(t.entry) order by (t.entry).created_at desc),'[]'::jsonb)
          into result from (select c as entry from private.direct_tool_consents c
            where c.workspace_id=p_workspace and (c.requester_id=actor or reviewer)
            order by c.created_at desc limit 50) t;
        return result;
    end if;
    if p_id is null or p_digest is null then raise exception 'Missing binding'; end if;
    if p_operation='request_tool' then
        if p_input is null or octet_length(p_input) not between 1 and
           (case when p_tool='media_info' then 8192 else 16384 end)
           or encode(extensions.digest(convert_to(p_input,'UTF8'),'sha256'),'hex')<>p_digest then
            raise exception 'Invalid input binding';
        end if;
        insert into private.direct_tool_consents(id,workspace_id,requester_id,tool_name,title,content_digest)
            values(p_id,p_workspace,actor,p_tool,p_title,p_digest) returning * into a;
    else
        select * into a from private.direct_tool_consents where id=p_id and workspace_id=p_workspace
            and content_digest=p_digest for update;
        if not found or a.expires_at<=clock_timestamp() then raise exception 'Consent unavailable'; end if;
        if p_operation in ('approve_tool','reject_tool') and reviewer and actor<>a.requester_id
            and a.state='pending' and private.job_actor_allowed(p_workspace,a.requester_id) then
            a.state:=case when p_operation='approve_tool' then 'approved' else 'rejected' end;
            a.reviewer_id:=actor;
            a.decided_at:=clock_timestamp();
        elsif p_operation='revoke_tool' and actor=a.requester_id and a.state in ('pending','approved') then
            a.state:='revoked';
        elsif actor=a.requester_id and a.state='approved' and p_tool=a.tool_name
              and private.share_reviewer_allowed(p_workspace,a.reviewer_id) then
            if p_operation='claim' and a.claimed_at is null then
                a.claimed_at:=clock_timestamp();
            elsif p_operation='consume' and a.claimed_at>clock_timestamp()-interval '10 seconds' then
                a.state:='executed';
                a.executed_at:=clock_timestamp();
            else
                raise exception 'Consent already used or unavailable';
            end if;
        else
            raise exception 'Forbidden' using errcode='42501';
        end if;
        update private.direct_tool_consents set state=a.state,reviewer_id=a.reviewer_id,
            decided_at=a.decided_at,claimed_at=a.claimed_at,executed_at=a.executed_at where id=a.id;
    end if;
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
        values(actor,p_workspace,'tool.consent.'||p_operation,
            jsonb_build_object('approval_id',a.id,'tool',a.tool_name,'state',a.state));
    return private.tool_consent_view(a);
end;
$$;
revoke all on function public.direct_tool_consent(uuid,text,uuid,text,text,text,text) from public,anon,service_role;
grant execute on function public.direct_tool_consent(uuid,text,uuid,text,text,text,text) to authenticated;
commit;
