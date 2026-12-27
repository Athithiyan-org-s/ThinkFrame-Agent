begin;

-- A review binds both immutable rows, including creation times. Deleting
-- and recreating a document at the same ID invalidates its old reviews.
create function private.document_history(p_workspace uuid, p_id uuid, p_offset integer, p_restore jsonb)
returns jsonb language plpgsql security definer set search_path='' set timezone='UTC' as $$
declare
  actor uuid := auth.uid();
  latest private.workspace_library_versions%rowtype;
  source private.workspace_library_versions%rowtype;
  result jsonb := '[]'::jsonb;
  item jsonb;
  review text;
  wanted integer;
begin
  if actor is null or private.job_actor_allowed(p_workspace, actor) is not true then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_id is null or p_offset is null or p_offset not between 0 and 300 then
    raise exception 'Invalid selection' using errcode='22023';
  end if;
  if p_restore is not null then
    if p_offset <> 0 or p_restore->'confirmed' is distinct from 'true'::jsonb
       or p_restore->>'actor_id' is distinct from actor::text
       or jsonb_typeof(p_restore->'source_revision') is distinct from 'number' then
      raise exception 'Confirm this version' using errcode='22023';
    end if;
    wanted := (p_restore->>'source_revision')::integer;
    -- Share the library save/delete lock through the entire compare and append.
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,23));
  end if;

  select * into latest from private.workspace_library_versions
    where workspace_id=p_workspace and actor_id=actor and id=p_id and kind='artifact'
    order by revision desc limit 1;
  for source in select * from private.workspace_library_versions
    where workspace_id=p_workspace and actor_id=actor and id=p_id and kind='artifact'
      and revision <= latest.revision and (wanted is null or revision=wanted)
    order by revision desc limit 30 offset p_offset
  loop
    item := to_jsonb(source);
    if source.revision < latest.revision and latest.revision < 100
       and (source.project,source.title,source.content) is distinct from
           (latest.project,latest.title,latest.content) then
      review := encode(sha256(convert_to(jsonb_build_array(
        'studio-restore-v1', to_jsonb(latest), item)::text, 'UTF8')), 'hex');
      item := item || jsonb_build_object('restore',jsonb_build_object('revision',latest.revision,'digest',review));
      if wanted is not null and p_restore->'revision'=to_jsonb(latest.revision)
         and p_restore->>'digest'=review then
        return jsonb_build_array(item) || private.workspace_library_impl(p_workspace, jsonb_build_object(
          'operation','save','kind','artifact','id',p_id,'revision',latest.revision,
          'title',source.title,'project',source.project,'content',source.content));
      end if;
    end if;
    result := result || jsonb_build_array(item);
  end loop;
  if p_restore is not null then
    raise exception 'Review current history' using errcode='23505';
  end if;
  return result;
end $$;

create function public.document_history(p_workspace uuid, p_id uuid, p_offset integer, p_restore jsonb)
returns jsonb language sql security invoker set search_path='' as $$
  select private.document_history(p_workspace,p_id,p_offset,p_restore)
$$;
revoke all on function public.document_history(uuid,uuid,integer,jsonb), private.document_history(uuid,uuid,integer,jsonb)
  from public, anon, authenticated, service_role;
grant execute on function public.document_history(uuid,uuid,integer,jsonb), private.document_history(uuid,uuid,integer,jsonb)
  to authenticated;

commit;
