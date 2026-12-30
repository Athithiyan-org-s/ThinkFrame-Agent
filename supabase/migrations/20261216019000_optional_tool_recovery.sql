-- Keep 18300's scoped recovery checks and single successor per plan.
-- Only the separately confirmed draft can require previously optional work.
begin;
create or replace function private.aai_remaining_work(info jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  original uuid:=(info->>'id')::uuid; plan uuid:=(info#>>'{activity,plan_id}')::uuid;
  prior private.aai_recovery_drafts%rowtype; source jsonb; item jsonb; fact jsonb; parents jsonb;
  pending jsonb:='[]'; retained jsonb:=info#>'{recovery,retained}'; required boolean:=false;
  pos integer:=0; target jsonb; proof text;
begin
  if info#>'{request,cancel_requested}' is distinct from 'false'::jsonb
    or info#>>'{request,job_state}' is distinct from 'succeeded'
    or info#>'{request,execution_success}' is distinct from 'false'::jsonb
    or plan is null or info#>>'{recovery,version}' is distinct from info->>'version'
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
  if jsonb_array_length(pending)=0 then return null; end if;
  -- A new objective needs at least one required output. When the original
  -- required work is complete, the user can separately request just the
  -- unsent optional outputs. Preserve every edge between those outputs.
  if required is not true then
    if exists(select from jsonb_array_elements(pending) d
              where d->'required' is distinct from 'false'::jsonb) then return null; end if;
    select jsonb_agg(jsonb_set(d,'{required}','true'::jsonb) order by ord)
      into pending from jsonb_array_elements(pending) with ordinality as work(d,ord);
  end if;
  target:=source||jsonb_build_object('deliverables',pending,
      'instructions','Complete the remaining local tool outputs from objective '||original::text||'.');
  proof:=encode(sha256(convert_to(jsonb_build_array(auth.uid(),info->'workspace_id',original,
      info->'version',plan,target)::text,'UTF8')),'hex');
  return jsonb_build_object('plan',plan,'digest',proof,'intake',target);
end $$;
revoke all on function private.aai_remaining_work(jsonb) from public,anon,authenticated,service_role;
commit;
