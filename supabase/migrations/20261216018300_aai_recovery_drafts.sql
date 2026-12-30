-- A successor is a private intake only. It has no request, grant or lease.
begin;
create table private.aai_recovery_drafts (
  plan_id uuid primary key references private.aai_bound_attempts(plan_id) on delete cascade,
  original_id uuid not null references private.objective_intakes(id) on delete cascade,
  draft_id uuid not null unique,
  digest text not null check(digest ~ '^[0-9a-f]{64}$'),
  created_at timestamptz not null default clock_timestamp(),
  check(original_id<>draft_id)
);
alter table private.aai_recovery_drafts enable row level security;
revoke all on private.aai_recovery_drafts from public,anon,authenticated,service_role;

-- Resolve one exact plan in the same transaction as the projection. Returning
-- no proposal leaves ordinary history and manual review available.
create function private.aai_remaining_work(info jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  original uuid:=(info->>'id')::uuid; plan uuid:=(info#>>'{activity,plan_id}')::uuid;
  prior private.aai_recovery_drafts%rowtype; source jsonb; item jsonb; fact jsonb; parents jsonb;
  pending jsonb:='[]'; retained jsonb:=info#>'{recovery,retained}'; required boolean:=false;
  pos integer:=0; target jsonb; proof text;
begin
  if plan is null or info#>>'{recovery,version}' is distinct from info->>'version'
    or info#>>'{activity,version}' is distinct from info->>'version'
    or jsonb_typeof(retained) is distinct from 'array' then return null; end if;
  select * into prior from private.aai_recovery_drafts where plan_id=plan and original_id=original;
  if found then
    return jsonb_build_object('draft',prior.draft_id,'plan',plan,'digest',prior.digest);
  end if;
  if exists(select from private.aai_recovery_drafts where draft_id=original) then return null; end if;
  select i.intake into source from private.objective_intakes i
    where i.id=original and i.workspace_id=(info->>'workspace_id')::uuid and i.actor_id=auth.uid()
      and i.version=(info->>'version')::integer and i.cancelled_at is null and i.erased_at is null
      and i.expires_at>clock_timestamp() and i.admitted_proposal is null for share;
  if not found or source->>'privacy' is distinct from 'local_only'
    or (source->>'deadline')::timestamptz<=clock_timestamp()
    or coalesce(jsonb_strip_nulls(source->'ceilings'),'{}')<>'{}'::jsonb
    or source->'sources'<>'[]'::jsonb or source->'constraints'<>'[]'::jsonb
    or source->'exclusions'<>'[]'::jsonb or source->'missing_inputs'<>'[]'::jsonb
    or jsonb_array_length(source->'deliverables') is distinct from jsonb_array_length(info#>'{activity,steps}')
    then return null; end if;
  for item in select value from jsonb_array_elements(source->'deliverables') loop
    fact:=info#>'{activity,steps}'->pos;
    pos:=pos+1;
    if fact->>'id' is distinct from item->>'id' or fact->'after' is distinct from item->'after'
      or item ? 'when' or item ? 'hosted_model' or item#>>'{operation,action}' is distinct from 'tool'
      or coalesce(item#>>'{operation,tool}','') not in ('sha256','line_diff','text_stats') then return null; end if;
    if retained ? (item->>'id') then
      if fact->>'status' is distinct from 'completed' or fact->'marked' is distinct from 'true'::jsonb
        then return null; end if;
      continue;
    end if;
    if fact->'marked' is distinct from 'false'::jsonb or coalesce(fact->>'status','') not in ('failed','skipped')
      or exists(select from private.aai_sandbox_dispatches d where d.job_id=(info#>>'{activity,job_id}')::uuid
        and d.step_id=item->>'id') then return null; end if;
    select coalesce(jsonb_agg(k order by ord),'[]'::jsonb) into parents
      from jsonb_array_elements_text(item->'after') with ordinality as edges(k,ord)
      where not (retained ? k);
    pending:=pending||jsonb_build_array(jsonb_set(item,'{after}',parents));
    required:=required or item->'required'='true'::jsonb;
  end loop;
  if required is not true or jsonb_array_length(pending)=0 then return null; end if;
  target:=source||jsonb_build_object('deliverables',pending,
      'instructions','Complete the remaining local tool outputs from objective '||original::text||'.');
  proof:=encode(sha256(convert_to(jsonb_build_array(auth.uid(),info->'workspace_id',original,
      info->'version',plan,target)::text,'UTF8')),'hex');
  return jsonb_build_object('plan',plan,'digest',proof,'intake',target);
end $$;
revoke all on function private.aai_remaining_work(jsonb) from public,anon,authenticated,service_role;

alter function public.objective_tool_review(uuid,uuid,integer) rename to review_before_remaining_work;
alter function public.review_before_remaining_work(uuid,uuid,integer) set schema private;
revoke all on function private.review_before_remaining_work(uuid,uuid,integer) from public,anon,authenticated,service_role;
create function public.objective_tool_review(p_workspace uuid,p_id uuid,p_version integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare info jsonb;
begin
  info:=private.review_before_remaining_work(p_workspace,p_id,p_version);
  return info||jsonb_build_object('remaining',private.aai_remaining_work(info));
end $$;
revoke all on function public.objective_tool_review(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.objective_tool_review(uuid,uuid,integer) to authenticated;

create function public.save_remaining_tool_work(p_workspace uuid,p_id uuid,p_version integer,p_plan uuid,
  p_digest text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare offer jsonb; saved jsonb; target uuid:=gen_random_uuid();
begin
  if p_confirmed is not true or auth.uid() is null or private.job_actor_allowed(p_workspace,auth.uid()) is not true
    or p_plan is null or p_digest is null then raise exception 'Confirmation required' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||':'||auth.uid()::text,55120));
  offer:=public.objective_tool_review(p_workspace,p_id,p_version)->'remaining';
  if offer->>'plan' is distinct from p_plan::text or offer->>'digest' is distinct from p_digest
    then raise exception 'Recovery changed' using errcode='23505'; end if;
  if offer ? 'draft' then return offer; end if;
  saved:=public.objective_intake(p_workspace,target,'submit',offer->'intake',null,null);
  if saved->>'id' is distinct from target::text or saved->>'actor_id' is distinct from auth.uid()::text
    or saved->>'workspace_id' is distinct from p_workspace::text or saved->'version' is distinct from '1'::jsonb
    or saved->'intake' is distinct from offer->'intake'
    then raise exception 'Unconfirmed intake' using errcode='23505'; end if;
  insert into private.aai_recovery_drafts(plan_id,original_id,draft_id,digest) values(p_plan,p_id,target,p_digest);
  return jsonb_build_object('plan',p_plan,'digest',p_digest,'draft',target);
end $$;
revoke all on function public.save_remaining_tool_work(uuid,uuid,integer,uuid,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.save_remaining_tool_work(uuid,uuid,integer,uuid,text,boolean) to authenticated;
commit;
