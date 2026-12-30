begin;
-- Only pure, agent-grantable sandbox operations. No client table grants.
create table private.aai_sandbox_permissions (
    workspace_id uuid not null references public.workspaces(id) on delete cascade,
    capability text not null check (capability in ('sha256','line_diff','text_stats')),
    granted_by uuid not null references auth.users(id) on delete cascade,
    changed_at timestamptz not null default clock_timestamp(),
    expires_at timestamptz not null,
    primary key(workspace_id, capability)
);
alter table private.aai_sandbox_permissions enable row level security;
revoke all on private.aai_sandbox_permissions from public, anon, authenticated, service_role;

create function public.set_aai_sandbox_permission(
    p_workspace uuid, p_capability text, p_enabled boolean
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
    until_at timestamptz;
begin
    if auth.uid() is null or p_enabled is null or
       private.has_workspace_role(p_workspace,array['owner']) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    until_at := clock_timestamp() + case when p_enabled then interval '1 hour' else interval '0' end;
    insert into private.aai_sandbox_permissions(workspace_id, capability, granted_by, expires_at)
    values(p_workspace,p_capability,auth.uid(),until_at)
    on conflict(workspace_id,capability) do update set
        granted_by=excluded.granted_by, changed_at=clock_timestamp(), expires_at=excluded.expires_at;
    return jsonb_build_object('capability',p_capability,'expires_at',until_at,'enabled',p_enabled);
end;
$$;
revoke all on function public.set_aai_sandbox_permission(uuid,text,boolean) from public,anon,service_role;
grant execute on function public.set_aai_sandbox_permission(uuid,text,boolean) to authenticated;

create or replace function private.evaluate_capability_eligibility(
    p_id uuid, p_workspace uuid, p_actor uuid, p_capability_name text
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
    permitted boolean := false;
    legacy boolean := false;
begin
    if auth.role() is distinct from 'service_role' or p_id is null
       or private.job_actor_allowed(p_workspace,p_actor) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    if to_regclass('private.capabilities') is not null then
        select exists(select 1 from private.capabilities
          where name=p_capability_name and (workspace_id=p_workspace or workspace_id is null)
          and available is true) into legacy;
    end if;
    if p_capability_name in ('sha256','line_diff','text_stats') then
        select exists(
            select 1 from private.aai_sandbox_permissions g
            join public.workspace_members m on m.workspace_id=g.workspace_id and m.user_id=g.granted_by
            where g.workspace_id=p_workspace and g.capability=p_capability_name
              and m.status='active' and m.role='owner' and g.expires_at>clock_timestamp()
        ) into permitted;
        permitted := permitted and (to_regclass('private.capabilities') is null or legacy);
    else
        permitted := legacy;
    end if;
    return jsonb_build_object('eligible',permitted,'reason',
      case when permitted then 'Authorized' else 'Missing or expired capability permission' end);
end;
$$;

create or replace function private.check_runtime_compatibility(
    p_id uuid, p_workspace uuid, p_actor uuid, p_plan jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
    item jsonb;
    reasons text[] := '{}';
begin
    if auth.role() is distinct from 'service_role' or p_id is null
       or private.job_actor_allowed(p_workspace,p_actor) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    if jsonb_typeof(p_plan->'steps') is distinct from 'array' then
        raise exception 'Invalid steps' using errcode='22023';
    end if;
    for item in select value from jsonb_array_elements(p_plan->'steps') loop
        if item->'executable' = 'false'::jsonb then
            continue; -- planner reports a limitation without dispatching
        end if;
        if coalesce(item->>'source','') not in ('rust','mcp')
           or (item->>'source'='rust') is distinct from
              (item->>'capability' in ('sha256','line_diff','text_stats'))
           or (private.evaluate_capability_eligibility(p_id,p_workspace,p_actor,item->>'capability')
               ->>'eligible') is distinct from 'true' then
            reasons := array_append(reasons,'Unavailable or incompatible step');
        end if;
    end loop;
    return jsonb_build_object('compatible',cardinality(reasons)=0,'reasons',reasons);
end;
$$;
commit;
