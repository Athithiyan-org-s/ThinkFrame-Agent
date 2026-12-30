begin;

-- One read for the current answer variants or a sandbox review, including
-- its final result and recovery report. Never read another member's copies.
create function private.objective_copy_status(p_workspace uuid, p_ids uuid[])
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  actor uuid := auth.uid();
  copies jsonb;
begin
  if actor is null or private.job_actor_allowed(p_workspace, actor) is not true then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_ids is null or cardinality(p_ids) not between 1 and 14
     or array_ndims(p_ids) <> 1
     or cardinality(p_ids) <> (select count(distinct id) from unnest(p_ids) ids(id)) then
    raise exception 'Invalid copy selection' using errcode='22023';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', latest.id, 'revision', latest.revision,
    'title', case when latest.original then latest.title end,
    'digest', case when latest.original then encode(sha256(convert_to(latest.body, 'UTF8')), 'hex') end
  )), '[]'::jsonb) into copies
  from (
    select distinct on (v.id) v.id, v.revision, v.title, v.content->>'text' as body,
      v.revision = 1 and v.kind = 'artifact' and not v.published and v.project = 'Objectives'
      and v.content = jsonb_build_object('studio', 'documents', 'text', v.content->>'text') as original
    from private.workspace_library_versions v
    where v.workspace_id = p_workspace and v.actor_id = actor and v.id = any(p_ids)
    order by v.id, v.revision desc
  ) latest;

  return jsonb_build_object('workspace_id', p_workspace, 'actor_id', actor, 'copies', copies);
end $$;

create function public.objective_copy_status(p_workspace uuid, p_ids uuid[])
returns jsonb language sql stable security invoker set search_path='' as $$
  select private.objective_copy_status(p_workspace, p_ids)
$$;

revoke all on function public.objective_copy_status(uuid,uuid[]), private.objective_copy_status(uuid,uuid[])
  from public, anon, authenticated, service_role;
grant execute on function public.objective_copy_status(uuid,uuid[]), private.objective_copy_status(uuid,uuid[])
  to authenticated;

-- Preserve the existing review contract for an empty library. Avoid an
-- additional remote call for new users and never send library rows in a
-- tool snapshot. The hint alone cannot establish that a copy is saved.
create or replace function public.objective_tool_review(p_workspace uuid,p_id uuid,p_version integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare info jsonb;
begin
  info := private.review_before_remaining_work(p_workspace,p_id,p_version);
  info := info || jsonb_build_object('remaining',private.aai_remaining_work(info));
  if info #>> '{request,job_state}' = 'succeeded'
     and exists(select from private.workspace_library_versions
                where workspace_id = p_workspace and actor_id = auth.uid()) then
    info := jsonb_set(info, '{request,has_library_items}', 'true'::jsonb);
  end if;
  return info;
end $$;

commit;
