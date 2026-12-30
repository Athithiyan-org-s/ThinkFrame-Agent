begin;
create table private.residency_history (
    run_id uuid references private.objective_model_runs(run_id) on delete cascade,
    fence integer not null,
    requested_at timestamptz not null,
    published_at timestamptz,
    lease_until timestamptz not null,
    primary key(run_id,fence)
);
alter table private.residency_history enable row level security;
alter table private.residency_history force row level security;
revoke all on private.residency_history from public,anon,authenticated,service_role;

create function private.save_residency_attempt() returns trigger
language plpgsql security definer set search_path='' as $$
begin
    insert into private.residency_history(run_id,fence,requested_at,published_at,lease_until)
    values(new.run_id,new.fence,new.requested_at,new.published_at,new.lease_until)
    on conflict(run_id,fence) do update set
        published_at=excluded.published_at,lease_until=excluded.lease_until;
    return new;
end;
$$;
revoke all on function private.save_residency_attempt() from public,anon,authenticated,service_role;
create trigger save_residency_attempt after insert or update on private.residency_requests
for each row execute function private.save_residency_attempt();
insert into private.residency_history select run_id,fence,requested_at,published_at,lease_until
from private.residency_requests on conflict do nothing;

create function public.read_residency_history(p_workspace uuid,p_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); result jsonb;
begin
    if actor is null or p_id is null or private.job_actor_allowed(p_workspace,actor) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    perform private.read_local_ai_run_impl(p_id,p_workspace);
    select jsonb_build_object(
        'context_bound', coalesce(r.context_binding->'route'=b.route and r.model_route=b.route,false),
        'attempts',coalesce((select jsonb_agg(jsonb_build_object(
            'attempt',h.fence,'requested',h.requested_at,'published',h.published_at,
            'expired',h.lease_until<=clock_timestamp()
        ) order by h.fence desc) from private.residency_history h where h.run_id=b.run_id),'[]'::jsonb)
    ) into result from private.objective_model_runs b
    join private.local_ai_runs r on r.id=b.run_id
    where b.run_id=p_id and b.actor_id=actor and b.workspace_id=p_workspace;
    if result is null then raise exception 'Unavailable' using errcode='42501'; end if;
    return result;
end;
$$;
revoke all on function public.read_residency_history(uuid,uuid) from public,anon,service_role;
grant execute on function public.read_residency_history(uuid,uuid) to authenticated;
commit;
