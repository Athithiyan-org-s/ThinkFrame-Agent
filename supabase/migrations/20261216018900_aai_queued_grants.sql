-- A workspace permission may narrow a queued run, never expand it.
-- Do not infer historical approval from the current permission table.
begin;
alter table private.aai_execution_requests add column queued_grants jsonb
  check (jsonb_typeof(queued_grants)='object' and octet_length(queued_grants::text)<=1024);

create index aai_dispatched_job on private.aai_execution_requests(job_id) where status='dispatched';

create function private.aai_grant_snapshot(p_workspace uuid, p_contract jsonb)
returns jsonb language sql security definer set search_path='' as $$
  select coalesce(jsonb_object_agg(capability,expires_at),'{}'::jsonb)
  from (
    select g.capability,g.expires_at
    from private.aai_sandbox_permissions g join public.workspace_members m
      on m.workspace_id=g.workspace_id and m.user_id=g.granted_by
    where g.workspace_id=p_workspace and m.role='owner' and m.status='active'
      and g.expires_at>clock_timestamp()
      and exists(select from jsonb_array_elements(p_contract->'deliverables') d
        where d#>>'{operation,action}'='tool' and d#>>'{operation,tool}'=g.capability
          and d->>'when' is null)
    order by g.capability for share of g,m
  ) allowed
$$;

create function private.pin_aai_grants() returns trigger
language plpgsql security definer set search_path='' as $$
declare contract jsonb;
begin
  if tg_op='UPDATE' then
    if new.queued_grants is distinct from old.queued_grants then
      raise exception 'Immutable queue permissions' using errcode='23505';
    end if;
    return new;
  end if;
  -- guard_required_aai_tools has already locked the current intake.
  select intake into strict contract from private.objective_intakes
    where id=new.objective_id and workspace_id=new.workspace_id
      and actor_id=new.actor_id and version=new.objective_version;
  new.queued_grants:=private.aai_grant_snapshot(new.workspace_id,contract);
  if exists(select from jsonb_array_elements(contract->'deliverables') d
    where d->'required' is distinct from 'false'::jsonb
      and not (new.queued_grants ? (d#>>'{operation,tool}'))) then
    raise exception 'Required permission unavailable' using errcode='23505';
  end if;
  return new;
end $$;
create trigger pin_aai_grants before insert or update of queued_grants
  on private.aai_execution_requests for each row execute function private.pin_aai_grants();

-- Compare instants, not PostgREST's choice of offset or fractional precision.
create function private.require_reviewed_grants(actual jsonb, expected jsonb)
returns void language plpgsql set search_path='' as $$
begin
  if jsonb_typeof(expected) is distinct from 'object' or octet_length(expected::text)>1024
     or actual is null or actual is distinct from (
       select coalesce(jsonb_object_agg(key,value::timestamptz),'{}'::jsonb)
       from jsonb_each_text(expected)
     ) then
    raise exception 'Reviewed permissions changed' using errcode='23505';
  end if;
end $$;

-- Retain the existing request identity, scope checks and idempotent response.
-- A changed optional grant rolls back the insert in the same transaction.
create function public.submit_reviewed_aai_execution(
  p_id uuid,p_workspace uuid,p_objective_id uuid,p_version integer,p_config jsonb,p_expected_grants jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare receipt jsonb;
begin
  receipt:=public.submit_reviewed_aai_execution(p_id,p_workspace,p_objective_id,p_version,p_config);
  perform private.require_reviewed_grants(receipt->'queued_grants',p_expected_grants);
  return receipt;
end $$;

-- Lock the reviewed objective before the permission rows, as on submission.
-- Serialize decisions spanning multiple capabilities in this workspace.
create function public.change_reviewed_aai_permission(
  p_workspace uuid,p_id uuid,p_version integer,p_capability text,p_enabled boolean,
  p_expected_expiry timestamptz,p_expected_grants jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare contract jsonb;
begin
  if private.has_workspace_role(p_workspace,array['owner']) is not true then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select i.intake into contract from private.objective_intakes i
    where i.id=p_id and i.workspace_id=p_workspace and i.actor_id=auth.uid()
      and i.version=p_version and i.admitted_proposal is null and i.erased_at is null
      and i.cancelled_at is null and i.expires_at>clock_timestamp() for share;
  if not found then raise exception 'Objective changed' using errcode='23505'; end if;
  perform pg_advisory_xact_lock(hashtextextended('thinkframe.aai.permissions.'||p_workspace::text,189));
  perform private.require_reviewed_grants(private.aai_grant_snapshot(p_workspace,contract),p_expected_grants);
  return public.change_reviewed_aai_permission(p_workspace,p_id,p_version,p_capability,p_enabled,p_expected_expiry);
end $$;

-- Expose the immutable limit through the existing fenced service-only read.
alter function public.read_claimed_aai_objective(uuid,uuid,bigint) rename to claimed_before_grants;
alter function public.claimed_before_grants(uuid,uuid,bigint) set schema private;
revoke all on function private.claimed_before_grants(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function public.read_claimed_aai_objective(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare claimed jsonb; grants jsonb;
begin
  claimed:=private.claimed_before_grants(p_id,p_worker,p_fence);
  if claimed is null then return null; end if;
  select coalesce(jsonb_agg(g.capability order by g.capability),'[]'::jsonb)
    into grants from private.aai_execution_requests r
    join private.aai_sandbox_permissions g on g.workspace_id=r.workspace_id
      and g.expires_at=(r.queued_grants->>g.capability)::timestamptz
    join public.workspace_members m on m.workspace_id=g.workspace_id and m.user_id=g.granted_by
      and m.role='owner' and m.status='active' and g.expires_at>clock_timestamp()
    where r.job_id=p_id and r.status='dispatched' and r.objective_id=(claimed->>'id')::uuid
      and r.workspace_id=(claimed->>'workspace_id')::uuid and r.actor_id=(claimed->>'actor_id')::uuid;
  return claimed||jsonb_build_object('admitted_tools',grants);
end $$;

-- Even an older worker must present the same still-live grant at the
-- one-way socket marker. Lock both the grant and its issuing membership.
create function private.require_queued_aai_grant() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  perform 1 from private.aai_execution_requests r
    join private.aai_sandbox_permissions g on g.workspace_id=r.workspace_id
      and g.capability=new.capability and g.expires_at=(r.queued_grants->>new.capability)::timestamptz
    join public.workspace_members m on m.workspace_id=g.workspace_id and m.user_id=g.granted_by
    where r.job_id=new.job_id and r.status='dispatched' and m.status='active' and m.role='owner'
      and g.expires_at>clock_timestamp() for share of g,m;
  if not found then raise exception 'Queue permission changed' using errcode='42501'; end if;
  return new;
end $$;
create trigger require_queued_aai_grant before insert on private.aai_sandbox_dispatches
  for each row execute function private.require_queued_aai_grant();

revoke all on function private.aai_grant_snapshot(uuid,jsonb),private.require_reviewed_grants(jsonb,jsonb),
  private.pin_aai_grants(),private.require_queued_aai_grant(),public.read_claimed_aai_objective(uuid,uuid,bigint),
  public.submit_reviewed_aai_execution(uuid,uuid,uuid,integer,jsonb,jsonb),
  public.change_reviewed_aai_permission(uuid,uuid,integer,text,boolean,timestamptz,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.read_claimed_aai_objective(uuid,uuid,bigint) to service_role;
grant execute on function public.submit_reviewed_aai_execution(uuid,uuid,uuid,integer,jsonb,jsonb),
  public.change_reviewed_aai_permission(uuid,uuid,integer,text,boolean,timestamptz,jsonb) to authenticated;
commit;
